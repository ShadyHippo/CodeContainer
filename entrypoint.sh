#!/usr/bin/env bash
set -euo pipefail

# --- file permissions ---------------------------------------------------------
# This container runs as root, so by default anything an agent writes to a
# shared mount - a finished encode, a rip, a file handed to another container -
# lands as root:root 0755/0644. A sibling container such as a file manager runs
# as nobody:users (99:100 on UnRaid): it can read those files, but it cannot
# move or delete them, because that needs write+execute on the *directory*.
# umask 0000 makes new directories 0777 and new files 0666, which is the
# convention for a shared NAS handoff folder. Set UMASK=0022 to restore the old
# root-only behaviour.
case "${UMASK:-0000}" in
  [0-7]|[0-7][0-7]|[0-7][0-7][0-7]|[0-7][0-7][0-7][0-7]) umask "${UMASK:-0000}" ;;
  *)
    printf '[entrypoint] UMASK must be octal (e.g. 0000 or 0022), got %s; using 0000\n' \
      "${UMASK}" >&2
    umask 0000
    ;;
esac

T3_HOST="${T3_HOST:-0.0.0.0}"
T3_PORT="${T3_PORT:-3773}"
T3CODE_HOME="${T3CODE_HOME:-/root/.t3code}"
OPENCODE_HOST="${OPENCODE_HOST:-0.0.0.0}"
OPENCODE_PORT="${OPENCODE_PORT:-4096}"
ENABLE_OPENCODE_SERVER="${ENABLE_OPENCODE_SERVER:-1}"
AUTO_PAIR="${AUTO_PAIR:-1}"
PAIR_TTL="${PAIR_TTL:-3650d}"       # T3 has no "never"; 10 years is the practical
PAIR_LABEL="${PAIR_LABEL:-boot}"    # equivalent, and it is overridable.
MISE_AUTO_INSTALL="${MISE_AUTO_INSTALL:-1}"
# Opt-in: `mise up` replaces every unpinned latest tool as root, so default off.
MISE_AUTO_UPGRADE="${MISE_AUTO_UPGRADE:-0}"
# Short synchronous bootstrap before startup; a full install continues in the
# background with MISE_INSTALL_TIMEOUT if this times out or fails.
MISE_SYNC_TIMEOUT="${MISE_SYNC_TIMEOUT:-120}"
MISE_INSTALL_TIMEOUT="${MISE_INSTALL_TIMEOUT:-1800}"
MISE_UPGRADE_TIMEOUT="${MISE_UPGRADE_TIMEOUT:-900}"
MISE_PROVISIONING_MARKER="${MISE_PROVISIONING_MARKER:-/tmp/codecontainer-mise-provisioning}"
MISE_SYNC_OK=1
PROJECTS_DIR="${PROJECTS_DIR:-/root/Projects}"
# Demo links. The public T3 hostname usually proxies only the app port, so the
# published preview range gets its own host - the direct LAN/mDNS name.
PREVIEW_HOST="${PREVIEW_HOST:-}"
# Inbound SSH for VS Code Remote-SSH / T3's "SSH environment". Key-only: sshd
# only starts when a public key is provided, so a container with no key is a
# container with no SSH listener.
ENABLE_SSH="${ENABLE_SSH:-1}"
SSH_STATE_DIR="${SSH_STATE_DIR:-/root/.config/ssh}"
SSH_AUTHORIZED_KEYS_FILE="${SSH_AUTHORIZED_KEYS_FILE:-/secrets/authorized_keys}"

# The one host path the container may touch. Everything else is container-local.
export T3CODE_HOME PROJECTS_DIR
mkdir -p "$PROJECTS_DIR" "$T3CODE_HOME"
install -d -m 0755 "${GOPATH:-/root/go}" "${CARGO_HOME:-/usr/local/cargo}"

# Clear any stale provisioning marker at startup, BEFORE the auto-install/mise
# guards, so it can never outlive a previous run (when auto-install is disabled
# or mise is missing). /tmp is normally wiped; env overrides need this too.
rm -f -- "${MISE_PROVISIONING_MARKER}" 2>/dev/null || true

# --- scratch hygiene ----------------------------------------------------------
# /tmp is expected to be a bind mount to a host scratch dir (compose.yaml) so
# that scratch never lands in UnRaid's Docker storage. Wipe it on start so it
# cannot accumulate. Guarded: if the bind is missing or points somewhere
# unexpected we do nothing, rather than risk deleting real data.
SCRATCH="${SCRATCH_DIR:-/tmp}"

# Returns 0 if the scratch dir is safe to wipe; otherwise prints the reason.
scratch_refusal_reason() {
  case "$SCRATCH" in
    /)
      echo "refusing to wipe the container root"
      return 1
      ;;
    /root/Projects | /root/Projects/*)
      echo "refusing to wipe the projects mount"
      return 1
      ;;
    /root)
      # Projects now live under HOME, so a stray SCRATCH_DIR=/root must never
      # walk into them (or into ~/.config, which holds credentials).
      echo "refusing to wipe the home directory"
      return 1
      ;;
  esac
  mountpoint -q "$SCRATCH" || {
    echo "${SCRATCH} is not a mountpoint (bind mount missing?)"
    return 1
  }
  return 0
}

wipe_scratch() {
  find "$SCRATCH" -mindepth 1 -maxdepth 1 -exec rm -rf -- {} + 2>/dev/null || true
}

if [ "${SCRATCH_WIPE_ON_START:-1}" = "1" ]; then
  if reason="$(scratch_refusal_reason)"; then
    wipe_scratch
    echo "[entrypoint] cleared scratch at ${SCRATCH}"
  else
    echo "[entrypoint] scratch wipe skipped: ${reason}"
  fi
fi

# If the caller passed a command, run it instead of the default services.
if [ "$#" -gt 0 ]; then
  exec "$@"
fi

# --- seed the "where am I" rules into every agent's config --------------------
# Written from the image on first boot, and again when a new image ships updated
# rules - but only while the copy is still ours. A file the user edited is left
# alone for good. The generated tooling block is refreshed separately, by
# `tooling`, so it never counts as an edit.
rules_hash() {  # hash the rules, ignoring the generated tooling block
  sed '/<!-- BEGIN:installed-tools -->/,/<!-- END:installed-tools -->/d' "$1" \
    | sha256sum | cut -d' ' -f1
}

seed_rules() {
  local src=/etc/codecontainer/AGENTS.md
  [ -f "$src" ] || return 0
  local stampdir=/root/.config/codecontainer want dst stamp cur
  want="$(rules_hash "$src")"
  mkdir -p "$stampdir"
  for dst in \
    "/root/.config/opencode/AGENTS.md" \
    "/root/.codex/AGENTS.md" \
    "/root/.claude/CLAUDE.md"
  do
    mkdir -p "$(dirname "$dst")"
    stamp="$stampdir/rules-$(printf '%s' "$dst" | tr '/' '-').sha"
    if [ ! -f "$dst" ]; then
      cp "$src" "$dst"
      printf '%s\n' "$want" > "$stamp"
      echo "[entrypoint] seeded agent rules -> $dst"
      continue
    fi
    cur="$(rules_hash "$dst")"
    if [ "$cur" = "$want" ]; then
      printf '%s\n' "$want" > "$stamp"
      continue
    fi
    if [ -f "$stamp" ] && [ "$cur" = "$(cat "$stamp")" ]; then
      cp "$src" "$dst"
      printf '%s\n' "$want" > "$stamp"
      echo "[entrypoint] refreshed agent rules -> $dst"
    fi
  done
}
seed_rules

# --- seed skills into every agent's skill directory ---------------------------
# T3 Code scans these roots for skills, and one SKILL.md works for all of them.
# Same rule as the agent rules above: seed when absent, refresh while the copy
# is still ours, and leave a file the user edited alone for good.
seed_skills() {
  local src=/etc/codecontainer/skills
  [ -d "$src" ] || return 0
  local stampdir=/root/.config/codecontainer
  mkdir -p "$stampdir"
  local dstroot srcfile name dst stamp want cur
  for dstroot in \
    "/root/.config/opencode/skills" \
    "/root/.codex/skills" \
    "/root/.claude/skills" \
    "/root/.agents/skills"
  do
    mkdir -p "$dstroot"
    for srcfile in "$src"/*/SKILL.md; do
      [ -f "$srcfile" ] || continue
      name="$(basename "$(dirname "$srcfile")")"
      dst="$dstroot/$name/SKILL.md"
      stamp="$stampdir/skill-$(printf '%s' "$dst" | tr '/' '-').sha"
      want="$(sha256sum "$srcfile" | cut -d' ' -f1)"
      mkdir -p "$(dirname "$dst")"
      if [ ! -f "$dst" ]; then
        cp "$srcfile" "$dst"
        printf '%s\n' "$want" > "$stamp"
        echo "[entrypoint] seeded skill -> $dst"
        continue
      fi
      cur="$(sha256sum "$dst" | cut -d' ' -f1)"
      if [ "$cur" = "$want" ]; then
        printf '%s\n' "$want" > "$stamp"
        continue
      fi
      if [ -f "$stamp" ] && [ "$cur" = "$(cat "$stamp")" ]; then
        cp "$srcfile" "$dst"
        printf '%s\n' "$want" > "$stamp"
        echo "[entrypoint] refreshed skill -> $dst"
      fi
    done
    # A skill this image no longer ships (renamed or removed) must not linger:
    # a box seeded from the previous image keeps full-send next to send-it.
    # Delete only the copy that is still ours (its hash matches its stamp).
    for d in "$dstroot"/*/; do
      [ -d "$d" ] || continue
      name="$(basename "$d")"
      [ -d "$src/$name" ] && continue
      dst="$dstroot/$name/SKILL.md"
      [ -f "$dst" ] || continue
      stamp="$stampdir/skill-$(printf '%s' "$dst" | tr '/' '-').sha"
      [ -f "$stamp" ] || continue
      if [ "$(sha256sum "$dst" | cut -d' ' -f1)" = "$(cat "$stamp")" ]; then
        rm -f "$dst"
        rmdir "$d" 2>/dev/null || true
        rm -f "$stamp"
        echo "[entrypoint] pruned removed skill -> $dst"
      fi
    done
  done
}
seed_skills

# --- deploy verification ------------------------------------------------------
# `ship` bakes the commit it built from into the image (build arg GIT_SHA) and
# leaves a marker before it asks DockerDeploy to recreate this container. The
# old container cannot watch the new one come up, so the check happens here:
# compare the marker with the commit this image was built from, record the
# result, and clear the marker. A release that never landed then shows up in
# the log instead of looking like a success.
verify_deploy() {
  local state=/root/.config/codecontainer
  local pending="$state/pending-deploy"
  local log="$state/deploy.log"
  [ -f "$pending" ] || return 0
  local want have
  want="$(sed -n 's/^sha=//p' "$pending" | head -1)"
  have="$(cat /etc/codecontainer/commit 2>/dev/null || echo unknown)"
  mkdir -p "$state"
  {
    echo "boot_at $(date -u +%FT%TZ)"
    echo "image_commit=$have"
    if [ -n "$want" ] && [ "$want" = "$have" ]; then
      echo "verified sha=$have"
    else
      echo "MISMATCH expected=${want:-?} running=$have"
    fi
  } >> "$log"
  rm -f "$pending"
}
verify_deploy

# --- npm: deny lifecycle scripts by default -----------------------------------
# `npm install` runs package-controlled code (preinstall/install/postinstall) as
# root, transitively, with GH_TOKEN in the environment. That is the realistic
# compromise path in this container - far more likely than a browser bug.
#
# Written to ~/.npmrc rather than ENV on purpose: environment config outranks a
# project's .npmrc, and a project must be able to opt back in deliberately.
# ~/.npmrc is not a bind mount, so it is re-created on every boot.
write_npmrc() {
  cat > "$HOME/.npmrc" <<'EOF'
# Written by the CodeContainer entrypoint - see config/AGENTS.md.
ignore-scripts=true
save-exact=true
fund=false
EOF
}
write_npmrc

# --- /secrets: public keys only ----------------------------------------------
# The mount is read-only and the only thing read from it is authorized_keys.
# Anything else in there is a surprise, and a token left on a host share is
# readable (sometimes writable) by everything that can see the share. Report it
# loudly rather than letting it sit there forever.
check_secrets() {
  local dir=/secrets f base
  [ -d "$dir" ] || return 0
  for f in "$dir"/*; do
    [ -e "$f" ] || continue
    base="$(basename "$f")"
    case "$base" in
      authorized_keys|name) continue ;;
    esac
    echo "[entrypoint] !! unexpected file in /secrets: ${base} (mode $(stat -c %a "$f" 2>/dev/null))"
    echo "[entrypoint]    /secrets is for ssh public keys only - delete it on the host"
  done
}
check_secrets

# --- scratch: sticky, so one agent cannot clobber another's files ------------
# /tmp is a host bind mount, so its mode comes from the host. 1777 is what /tmp
# must be; without the sticky bit any process can replace another's file.
chmod 1777 "${SCRATCH_DIR:-/tmp}" 2>/dev/null || true

# --- pairing link -------------------------------------------------------------
# T3's own startup URL contains the CONTAINER's address, which nothing outside
# the host can reach, and its token dies 5 minutes after boot.
#
# Pairings persist in the state volume, so a device pairs ONCE and stays paired
# across restarts and rebuilds. Minting a link on every boot would churn
# credentials and - worse - make it look like re-pairing is needed. So a link is
# only minted when nothing is paired yet.
print_pairing() {
  [ "$AUTO_PAIR" = "1" ] || return 0

  if [ -z "${PUBLIC_HOST:-}" ]; then
    echo "[entrypoint] PUBLIC_HOST not set - skipping pairing link"
    return 0
  fi

  # wait for the server to answer before asking it anything
  for _ in $(seq 1 90); do
    (exec 3<>"/dev/tcp/127.0.0.1/${T3_PORT}") 2>/dev/null && break
    sleep 1
  done

  local sessions
  sessions="$("${T3_CMD[@]}" auth session list --json 2>/dev/null |
    python3 -c 'import sys, json
try:
    print(len(json.load(sys.stdin)))
except Exception:
    print(0)' 2>/dev/null || echo 0)"

  if [ "${sessions:-0}" -gt 0 ]; then
    echo "[entrypoint] ${sessions} device(s) already paired - no new link needed"
    echo "[entrypoint] to add another device:  docker compose exec code pair"
    return 0
  fi

  # Nothing paired yet. Drop UNUSED links minted by earlier boots so only one is
  # ever valid. Consumed tokens are not "active", so paired devices are never
  # touched.
  local id
  for id in $("${T3_CMD[@]}" auth pairing list 2>/dev/null | grep -F "(${PAIR_LABEL})" | awk '{print $1}'); do
    "${T3_CMD[@]}" auth pairing revoke "$id" >/dev/null 2>&1 && echo "[entrypoint] revoked stale pairing link ${id}"
  done

  local out url
  if ! out="$("${T3_CMD[@]}" auth pairing create \
      --base-url "http://${PUBLIC_HOST}:${T3_PORT}" \
      --ttl "${PAIR_TTL}" --label "${PAIR_LABEL}" 2>&1)"; then
    echo "[entrypoint] could not mint a pairing link: ${out}"
    return 0
  fi
  url="$(printf '%s\n' "${out}" | grep -oE 'https?://[^[:space:]]+/pair#token=[A-Za-z0-9]+' | head -n1)"

  printf '\n'
  printf '  ============= PAIRING LINK  (first device only) =============\n'
  printf '  Ignore the "Pairing URL" T3 printed above: it contains the\n'
  printf '  container internal address, which nothing can reach, and its\n'
  printf '  token dies after 5 minutes.\n'
  printf '\n'
  printf '  Pairings persist in the state volume, so this is ONE-TIME per\n'
  printf '  device, not per boot. Add more later with:\n'
  printf '      docker compose exec code pair\n'
  printf '\n'
  printf '    %s\n\n' "${url:-${out}}"
  if [ -n "${url}" ] && [ "${PAIR_QR:-1}" = "1" ] && command -v qrencode >/dev/null 2>&1; then
    qrencode -t ANSIUTF8 "${url}"
    printf '\n'
  fi
  printf '  expires: %s   label: %s   (revoke: t3 auth pairing list|revoke <id>)\n' "${PAIR_TTL}" "${PAIR_LABEL}"
  printf '  ============================================================\n\n'
}

# --- toolchains (mise) --------------------------------------------------------
# The image bakes mise itself, node, Python, the C toolchain, Playwright and the
# apt stack. It does NOT bake the fast-moving tools: /etc/mise/config.toml lists
# Go/Rust, gopls/goimports/dlv, rust-analyzer, uv, bun, deno, typst,
# lua-language-server and the Node JS tooling/LSPs, provisioned into the /mise
# bind mount on boot by `mise install`. No rebuild or redeploy needed.
#
# `mise install` runs synchronously before services start with a short bound
# (MISE_SYNC_TIMEOUT, default 120s, TERM + 15s kill-after) so moved tools and
# the rendered rules block exist before agents/T3 connect in the normal case.
# If it fails or times out, a provisioning marker (`pending`) stays in place
# and a full background retry (MISE_INSTALL_TIMEOUT, default 1800s) runs after
# startup; a successful sync/retry install clears it, a failed retry writes
# `failed`, and startup clears any stale marker before the guards. Running
# `mise install` manually does not clear the marker itself; the next successful
# sync/retry or a container restart does. The container still starts with node,
# Python and the C toolchain from the image regardless. The marker is
# /tmp-based (wiped on start) and env-overridable (MISE_PROVISIONING_MARKER)
# for tests.
#
# `mise up` (which replaces every unpinned latest tool as root) is opt-in:
# MISE_AUTO_UPGRADE=1 runs it in the background after startup (including first
# boot, after any retry), then refreshes the tooling block. The default update
# path is manual `mise up` in the container (no rebuild).
mise_mark_pending() {
  mkdir -p "$(dirname "$MISE_PROVISIONING_MARKER")" 2>/dev/null || true
  printf 'pending\n' > "$MISE_PROVISIONING_MARKER" 2>/dev/null || true
}

mise_mark_failed() {
  mkdir -p "$(dirname "$MISE_PROVISIONING_MARKER")" 2>/dev/null || true
  printf 'failed\n' > "$MISE_PROVISIONING_MARKER" 2>/dev/null || true
}

mise_clear_pending() {
  rm -f -- "$MISE_PROVISIONING_MARKER" 2>/dev/null || true
}

prep_mise_install() {
  command -v mise >/dev/null 2>&1 || return 0
  [ "${MISE_AUTO_INSTALL}" = "1" ] || return 0

  MISE_SYNC_OK=0
  mise_mark_pending
  if timeout --signal=TERM --kill-after=15 "${MISE_SYNC_TIMEOUT}" \
      mise install >/tmp/mise-install.log 2>&1; then
    MISE_SYNC_OK=1
    mise_clear_pending
    echo "[entrypoint] mise ready: $(MISE_OFFLINE=1 mise ls --global --installed 2>/dev/null | wc -l) tool(s) installed"
  else
    echo "[entrypoint] mise sync install failed or timed out after ${MISE_SYNC_TIMEOUT}s - continuing startup; background retry pending"
    tail -3 /tmp/mise-install.log 2>/dev/null | sed 's/^/[entrypoint]   /'
  fi
  return 0
}

# Background retry after a failed/timed-out synchronous bootstrap. Success
# clears the marker; failure records an explicit failed state so tooling and
# doctor report it until the next successful sync/retry install or restart
# (a manual `mise install` does not clear the marker itself).
prep_mise_retry() {
  command -v mise >/dev/null 2>&1 || return 0
  [ "${MISE_AUTO_INSTALL}" = "1" ] || return 0
  [ "${MISE_SYNC_OK:-1}" = "1" ] && return 0

  mise_mark_pending
  if timeout --signal=TERM --kill-after=30 "${MISE_INSTALL_TIMEOUT}" \
      mise install >/tmp/mise-install.log 2>&1; then
    MISE_SYNC_OK=1
    mise_clear_pending
    echo "[entrypoint] mise ready after background retry: $(MISE_OFFLINE=1 mise ls --global --installed 2>/dev/null | wc -l) tool(s) installed"
  else
    mise_mark_failed
    echo "[entrypoint] mise background retry failed or timed out - run \`mise install\` (image toolchains node/Python/C still available)"
    tail -3 /tmp/mise-install.log 2>/dev/null | sed 's/^/[entrypoint]   /'
  fi
  return 0
}

prep_mise_upgrade() {
  command -v mise >/dev/null 2>&1 || return 0
  [ "${MISE_AUTO_INSTALL}" = "1" ] && [ "${MISE_AUTO_UPGRADE}" = "1" ] || return 0

  if timeout --signal=TERM --kill-after=30 "${MISE_UPGRADE_TIMEOUT}" \
      mise up >/tmp/mise-upgrade.log 2>&1; then
    echo "[entrypoint] mise tools up to date"
  else
    echo "[entrypoint] mise up failed or timed out - keeping installed tool versions"
    tail -3 /tmp/mise-upgrade.log 2>/dev/null | sed 's/^/[entrypoint]   /'
  fi
  return 0
}

banner() {
  printf '\n'
  printf '  CodeContainer  |  T3 Code + OpenCode  |  Ubuntu 26.04\n'
  printf '  ---------------------------------------------------------------\n'
  printf '  T3 Code UI     ->  http://%s:%s\n' "${PUBLIC_HOST:-<host>}" "${T3_PORT}"
  printf '  OpenCode API   ->  http://%s:%s\n' "${PREVIEW_HOST}" "${OPENCODE_PORT}"
  if [ -n "${PORT_BASE:-}" ]; then
    printf '  App previews   ->  http://%s:%s-%s\n' "${PREVIEW_HOST:-<host>}" "${PORT_BASE}" "${PORT_END:-30099}"
  else
    printf '  App previews   ->  http://%s:<port>\n' "${PREVIEW_HOST:-<host>}"
  fi
  printf '  ---------------------------------------------------------------\n'
  printf '  projects       ->  %s   (only host path mounted)\n' "$PROJECTS_DIR"
  printf '  scratch        ->  %s\n' "${SCRATCH}"
  printf '  shell          ->  docker exec -it <container> bash\n'
  printf '  pair a device  ->  docker compose exec code pair\n'
  printf '  first run      ->  opencode auth login\n'
  printf '  agent rules    ->  /root/.config/opencode/AGENTS.md\n'
  printf '  image commit   ->  %s\n' "$(cat /etc/codecontainer/commit 2>/dev/null || echo unknown)"
  printf '  T3 pairing token below is a password. Do not expose this port.\n\n'
}

# --- OpenCode (npm-global in ~/.local, updated by T3 Code) --------------------
# T3 Code only offers a working "Update now" for install kinds it can drive
# itself (npm-global, brew, native). A mise-managed copy is classified as
# manual: T3 shows "Update available" with no button and cannot update it even
# though `mise up` refreshes the tool. So OpenCode lives where T3 expects a
# provider CLI to live - npm-global under ~/.local, a bind mount that is first
# on PATH and survives rebuilds.
#
# This BLOCKS on purpose before T3 starts. T3 probes for the opencode provider
# when it boots, and its periodic health checks do not re-scan, so an install
# that finished afterwards would go unnoticed until a manual refresh.
#
# OPENCODE_CHANNEL picks the first-boot version (default: latest). After that,
# T3 owns updates - this only fills an empty install.
OPENCODE_PREFIX="${OPENCODE_PREFIX:-/root/.local}"
OPENCODE_PACKAGE="${OPENCODE_PACKAGE:-@opencode/cli}"

# Older images managed OpenCode with mise. /mise is a bind mount, so the install
# and its shim outlive an image rebuild and would shadow the npm copy on PATH.
# Remove them here rather than relying on the rebuild, and drop a stale entry
# from the system config so the next `mise install` cannot resurrect it.
migrate_opencode_from_mise() {
  local config=/etc/mise/config.toml
  if [ -e /mise/shims/opencode ] || [ -d /mise/installs/opencode ]; then
    if command -v mise >/dev/null 2>&1; then
      mise uninstall opencode >/dev/null 2>&1 || true
    fi
    # /mise is a bind mount, so a failed or partial uninstall would leave a
    # copy that shadows the npm one on PATH. Remove the tool's tree outright.
    rm -rf /mise/installs/opencode
    rm -f /mise/shims/opencode
    echo "[entrypoint] moved opencode out of mise (T3 Code owns updates now)"
  fi
  if [ -f "$config" ] && grep -qE '^[[:space:]]*opencode[[:space:]]*=' "$config"; then
    sed -i -E '/^[[:space:]]*opencode[[:space:]]*=/d' "$config"
  fi
}

ensure_opencode() {
  migrate_opencode_from_mise

  if command -v opencode >/dev/null 2>&1; then
    echo "[entrypoint] opencode present: $(opencode --version 2>&1 | head -1)"
    return 0
  fi

  echo "[entrypoint] installing opencode via npm into ${OPENCODE_PREFIX} (first boot only)..."
  mkdir -p "${OPENCODE_PREFIX}/lib"
  local log=/tmp/opencode-install.log
  local spec="${OPENCODE_PACKAGE}@${OPENCODE_CHANNEL:-latest}"
  if ! timeout --signal=TERM --kill-after=30 "${OPENCODE_INSTALL_TIMEOUT:-300}" \
    npm install -g --prefix "${OPENCODE_PREFIX}" \
      --ignore-scripts=false --allow-scripts="${OPENCODE_PACKAGE}" \
      "$spec" >"$log" 2>&1; then
    # Older npm builds reject --allow-scripts; they run lifecycle scripts anyway.
    echo "[entrypoint] npm rejected --allow-scripts, retrying without it"
    if ! timeout --signal=TERM --kill-after=30 "${OPENCODE_INSTALL_TIMEOUT:-300}" \
      npm install -g --prefix "${OPENCODE_PREFIX}" \
        --ignore-scripts=false "$spec" >>"$log" 2>&1; then
      echo "[entrypoint] !! opencode install failed - T3 will show it as unavailable"
      tail -3 "$log" 2>/dev/null | sed 's/^/[entrypoint]   /'
      return 0
    fi
  fi
  hash -r 2>/dev/null || true
  echo "[entrypoint] opencode ready: $(opencode --version 2>&1 | head -1)"
  return 0
}

# --- T3 Code (npm-global in ~/.local, persists across rebuilds) ---------------
# T3 is installed into the persistent ~/.local prefix on first boot (or when
# upgrading from an image that baked it into /usr/local). The npm package is a
# small launcher; its runtime binary is downloaded under $T3CODE_HOME/runtime
# (also a bind mount), so the install and the downloaded runtime both survive
# rebuilds/restarts. `npm install -g --prefix ~/.local t3@latest` updates it
# durably; `t3 update` only downloads a runtime and does not replace the npm
# launcher. The baked-in-image copy is legacy only and disappears on rebuild.
#
# T3_CHANNEL switches this boot to `npx -y ${T3_PACKAGE}@${T3_CHANNEL}` and
# skips ensure_t3 entirely (no first-boot install blocking an override).
T3_PREFIX="${T3_PREFIX:-/root/.local}"
T3_PACKAGE="${T3_PACKAGE:-t3}"
T3_CHANNEL="${T3_CHANNEL:-}"
T3_CMD=()

t3_read_version() {  # pkg_dir -> version or empty; never fails
  local pkg_dir="${1:-}" pkg_json
  [ -n "$pkg_dir" ] || return 0
  pkg_json="${pkg_dir}/package.json"
  [ -r "$pkg_json" ] || return 0
  sed -n 's/^[[:space:]]*"version"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' \
    "$pkg_json" 2>/dev/null | head -n1 || true
}

t3_pkg_version() {
  t3_read_version "${T3_PREFIX}/lib/node_modules/${T3_PACKAGE}" 2>/dev/null || true
}

t3_version_is_stable() {
  local v="${1:-}"
  [ -n "$v" ] || return 1
  case "$v" in *-*) return 1 ;; esac
  [[ "$v" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || return 1
  return 0
}

t3_version_matches() {  # installed requested
  local installed="${1:-}" requested="${2:-}"
  [ -n "$installed" ] || return 1
  case "$requested" in
    latest)
      # latest means stable: an installed prerelease is always a mismatch.
      t3_version_is_stable "$installed"
      ;;
    nightly|preview)
      case "$installed" in
        *-"$requested"|*-"$requested".*) return 0 ;;
        *) return 1 ;;
      esac
      ;;
    *)
      [ "$installed" = "$requested" ]
      ;;
  esac
}

T3_WORK_DIR=""
_T3_RECOVER_ACTIVE=0
_T3_RECOVER_PREFIX=""
_T3_RECOVER_LIVE_PKG=""
_T3_RECOVER_BACKUP=""
_T3_RECOVER_BACKUP_PKG=""
_T3_PKG_MOVED=0
_T3_PKG_SWAP_STARTED=0
_T3_BIN_SWAP_STARTED=0
_T3_BIN_NAMES=()

cleanup_t3_work() {
  if [ -n "${T3_WORK_DIR:-}" ] && [ -d "$T3_WORK_DIR" ]; then
    rm -rf -- "$T3_WORK_DIR" 2>/dev/null || true
  fi
  T3_WORK_DIR=""
}

t3_recover_swap() {
  [ "${_T3_RECOVER_ACTIVE:-0}" = "1" ] || return 0
  _T3_RECOVER_ACTIVE=0
  local n p
  if [ "${_T3_PKG_SWAP_STARTED:-0}" = "1" ] && [ -n "${_T3_RECOVER_LIVE_PKG:-}" ]; then
    rm -rf -- "${_T3_RECOVER_LIVE_PKG}" 2>/dev/null || true
  fi
  if [ "${_T3_PKG_MOVED:-0}" = "1" ] && [ -n "${_T3_RECOVER_LIVE_PKG:-}" ] && [ -n "${_T3_RECOVER_BACKUP_PKG:-}" ]; then
    mkdir -p -- "$(dirname -- "${_T3_RECOVER_LIVE_PKG}")" 2>/dev/null || true
    mv -- "${_T3_RECOVER_BACKUP_PKG}" "${_T3_RECOVER_LIVE_PKG}" 2>/dev/null || true
  fi
  if [ "${_T3_BIN_SWAP_STARTED:-0}" = "1" ]; then
    for n in "${_T3_BIN_NAMES[@]}"; do
      rm -f -- "${_T3_RECOVER_PREFIX}/bin/${n}" 2>/dev/null || true
    done
  fi
  for n in "${_T3_BIN_NAMES[@]}"; do
    p="${_T3_RECOVER_BACKUP}/bin/${n}"
    if [ -e "$p" ] || [ -L "$p" ]; then
      mkdir -p -- "${_T3_RECOVER_PREFIX}/bin" 2>/dev/null || true
      mv -- "$p" "${_T3_RECOVER_PREFIX}/bin/${n}" 2>/dev/null || true
    fi
  done
  _T3_PKG_MOVED=0
  _T3_PKG_SWAP_STARTED=0
  _T3_BIN_SWAP_STARTED=0
  hash -r 2>/dev/null || true
}

cleanup_t3_state() {
  t3_recover_swap || true
  cleanup_t3_work || true
}

t3_live_healthy() {  # prefix package
  local prefix="$1" pkg="$2"
  [ -x "${prefix}/bin/t3" ] \
    && [ -d "${prefix}/lib/node_modules/${pkg}" ] \
    && [ -r "${prefix}/lib/node_modules/${pkg}/package.json" ]
}

t3_package_bin_entries() {  # pkg_dir -> "name<TAB>target" lines from package.json bin
  local pkg_json="${1:-}/package.json"
  [ -r "$pkg_json" ] || return 0
  python3 - "$pkg_json" <<'PY' 2>/dev/null || true
import json
import sys

try:
    with open(sys.argv[1], encoding="utf-8") as fh:
        data = json.load(fh)
except Exception:
    raise SystemExit(0)
if not isinstance(data, dict):
    raise SystemExit(0)
name = data.get("name")
bins = data.get("bin")
entries = {}
if isinstance(bins, str) and bins and isinstance(name, str) and name:
    entries[name.rsplit("/", 1)[-1]] = bins
elif isinstance(bins, dict):
    for key, value in bins.items():
        if isinstance(key, str) and isinstance(value, str) and key and value:
            entries[key] = value
for key, value in entries.items():
    print(f"{key}\t{value}")
PY
}

t3_recovery_touch_bin() {  # work prefix name -> preserve any existing live bin before changing it
  local work="$1" prefix="$2" name="$3"
  local touched="${work}/touched-bins"
  local saved="${work}/pre-recovery-bin"
  local live="${prefix}/bin/${name}"
  mkdir -p -- "$saved" "${prefix}/bin" 2>/dev/null || true
  if ! grep -Fxq -- "$name" "$touched" 2>/dev/null; then
    printf '%s\n' "$name" >> "$touched" 2>/dev/null || true
    if [ -e "$live" ] || [ -L "$live" ]; then
      mv -- "$live" "${saved}/${name}" 2>/dev/null || rm -f -- "$live" 2>/dev/null || true
    fi
  else
    rm -f -- "$live" 2>/dev/null || true
  fi
}

t3_recovery_rollback_bins() {  # work prefix -> undo bin changes, keep backup bins in backup
  local work="$1" prefix="$2"
  local touched="${work}/touched-bins"
  local saved="${work}/pre-recovery-bin"
  local backup_bins="${work}/backup/bin"
  local name live
  [ -r "$touched" ] || return 0
  while IFS= read -r name; do
    [ -n "$name" ] || continue
    live="${prefix}/bin/${name}"
    if [ -e "$live" ] || [ -L "$live" ]; then
      mkdir -p -- "$backup_bins" 2>/dev/null || true
      if [ -e "${backup_bins}/${name}" ] || [ -L "${backup_bins}/${name}" ]; then
        rm -f -- "$live" 2>/dev/null || true
      else
        mv -- "$live" "${backup_bins}/${name}" 2>/dev/null || rm -f -- "$live" 2>/dev/null || true
      fi
    fi
    if [ -e "${saved}/${name}" ] || [ -L "${saved}/${name}" ]; then
      mkdir -p -- "${prefix}/bin" 2>/dev/null || true
      mv -- "${saved}/${name}" "$live" 2>/dev/null || true
    fi
  done < "$touched"
}

# Recover from SIGKILL/OOM mid T3 swap: work dirs are hidden ${T3_PREFIX}/.t3-work.*
# directories with a backup package (backup/lib/node_modules/<pkg>/package.json;
# backup/bin entries may be absent if the kill landed between moving the package
# and the bin links). Restore the newest recoverable backup if the live install
# is missing/broken, reconstructing bin links from package.json when needed;
# prune stale work dirs once live is healthy. Never touches any other path
# under ${T3_PREFIX}.
recover_t3_workdirs() {
  local prefix="${T3_PREFIX:-/root/.local}"
  local pkg="${T3_PACKAGE:-t3}"
  local live_pkg="${prefix}/lib/node_modules/${pkg}"
  local work backup_pkg mtime best="" best_mtime=0
  local live_ok=0 ver=""
  [ -d "$prefix" ] || return 0

  if t3_live_healthy "$prefix" "$pkg"; then
    live_ok=1
  fi

  if [ "$live_ok" = 0 ]; then
    for work in "${prefix}"/.t3-work.*; do
      [ -d "$work" ] && [ ! -L "$work" ] || continue
      backup_pkg="${work}/backup/lib/node_modules/${pkg}"
      if [ -d "$backup_pkg" ] && [ -r "${backup_pkg}/package.json" ]; then
        mtime="$(stat -c '%Y' "${work}/backup" 2>/dev/null || echo 0)"
        case "$mtime" in ''|*[!0-9]*) mtime=0 ;; esac
        if [ -z "$best" ] || [ "$mtime" -gt "$best_mtime" ]; then
          best="$work"
          best_mtime="$mtime"
        fi
      else
        echo "[entrypoint] ignoring incomplete t3 recovery backup: ${work}"
      fi
    done
  fi

  if [ "$live_ok" = 0 ] && [ -n "$best" ]; then
    local best_backup_pkg="${best}/backup/lib/node_modules/${pkg}"
    local pre_pkg="${best}/pre-recovery-pkg"
    local bin_failed=0 name target
    local bin

    mkdir -p -- "$(dirname -- "$live_pkg")" "${prefix}/bin" 2>/dev/null || true
    if [ -e "$live_pkg" ] || [ -L "$live_pkg" ]; then
      if ! mv -- "$live_pkg" "$pre_pkg" 2>/dev/null; then
        echo "[entrypoint] !! could not move existing t3 package aside for recovery; leaving workdir for inspection"
        return 0
      fi
    fi
    if ! mv -- "$best_backup_pkg" "$live_pkg" 2>/dev/null; then
      if [ -e "$pre_pkg" ] || [ -L "$pre_pkg" ]; then
        mv -- "$pre_pkg" "$live_pkg" 2>/dev/null || true
      fi
      echo "[entrypoint] !! could not move t3 backup into live path; leaving workdir for inspection"
      return 0
    fi

    # Restore saved bin entries first, if the backup had them.
    for bin in "${best}"/backup/bin/*; do
      { [ -e "$bin" ] || [ -L "$bin" ]; } || continue
      name="$(basename -- "$bin")"
      t3_recovery_touch_bin "$best" "$prefix" "$name"
      if ! mv -- "$bin" "${prefix}/bin/${name}" 2>/dev/null; then
        bin_failed=1
        echo "[entrypoint] !! could not restore t3 bin ${name}"
        break
      fi
    done

    # Narrow crash window: package was backed up before bin links were moved.
    # If live bin/t3 is still missing/broken (even after the restored package
    # made a dangling live symlink valid), reconstruct bins from package.json.
    if [ "$bin_failed" = 0 ] && [ ! -x "${prefix}/bin/t3" ]; then
      while IFS=$'\t' read -r name target; do
        [ -n "$name" ] || continue
        [ -n "$target" ] || continue
        target="${target#./}"
        case "$target" in
          /*|../*|*/../*|*/..) continue ;;
        esac
        t3_recovery_touch_bin "$best" "$prefix" "$name"
        if ! ln -s -- "../lib/node_modules/${pkg}/${target}" "${prefix}/bin/${name}" 2>/dev/null; then
          bin_failed=1
          echo "[entrypoint] !! could not reconstruct t3 bin ${name}"
          break
        fi
      done < <(t3_package_bin_entries "$live_pkg")
    fi

    if [ "$bin_failed" = 0 ] && t3_live_healthy "$prefix" "$pkg"; then
      live_ok=1
      ver="$(t3_read_version "$live_pkg" 2>/dev/null || true)"
      echo "[entrypoint] recovered t3 from interrupted upgrade${ver:+: $ver} (workdir $(basename -- "$best"))"
    else
      # Roll back: bins first, then package, so the backup stays complete/recoverable.
      t3_recovery_rollback_bins "$best" "$prefix"
      mkdir -p -- "$(dirname -- "$best_backup_pkg")" 2>/dev/null || true
      if [ -e "$live_pkg" ] || [ -L "$live_pkg" ]; then
        mv -- "$live_pkg" "$best_backup_pkg" 2>/dev/null || rm -rf -- "$live_pkg" 2>/dev/null || true
      fi
      if [ -e "$pre_pkg" ] || [ -L "$pre_pkg" ]; then
        mkdir -p -- "$(dirname -- "$live_pkg")" 2>/dev/null || true
        mv -- "$pre_pkg" "$live_pkg" 2>/dev/null || true
      fi
      echo "[entrypoint] !! failed to restore t3 backup from $(basename -- "$best"); rolled package back; leaving workdir for inspection"
      return 0
    fi
  fi

  if [ "$live_ok" = 1 ]; then
    for work in "${prefix}"/.t3-work.*; do
      [ -d "$work" ] && [ ! -L "$work" ] || continue
      rm -rf -- "$work" 2>/dev/null || true
    done
  fi
  return 0
}

t3_npm_install() {  # spec prefix log -> 0 on success
  local spec="$1" prefix="$2" log="$3"
  mkdir -p -- "$prefix" 2>/dev/null || return 1
  timeout --signal=TERM --kill-after=30 "${T3_INSTALL_TIMEOUT:-300}" \
    npm install -g --prefix "$prefix" --ignore-scripts --no-fund --no-audit \
      "$spec" >"$log" 2>&1
}

_ensure_t3_install() {
  local requested="${T3_VERSION:-latest}"
  local live_pkg="${T3_PREFIX}/lib/node_modules/${T3_PACKAGE}"
  local spec="${T3_PACKAGE}@${requested}"
  local log=/tmp/t3-install.log
  local had_install=0 live_ver="" new_ver="" staged_ver=""
  local stage stage_pkg backup backup_pkg p base
  local -a bin_names=()

  if [ -x "${T3_PREFIX}/bin/t3" ]; then
    had_install=1
    live_ver="$(t3_pkg_version 2>/dev/null || true)"
    if t3_version_matches "$live_ver" "$requested"; then
      echo "[entrypoint] t3 present in ${T3_PREFIX}${live_ver:+: ${live_ver}}"
      return 0
    fi
    echo "[entrypoint] t3 needs reinstall (${live_ver:-unknown} does not match ${requested}); staging ${spec}..."
  else
    echo "[entrypoint] installing ${spec} via npm into ${T3_PREFIX} (first boot only)..."
  fi

  mkdir -p -- "${T3_PREFIX}" 2>/dev/null || {
    echo "[entrypoint] !! could not create ${T3_PREFIX}; falling back to npx ${spec}"
    return 0
  }
  T3_WORK_DIR="$(mktemp -d "${T3_PREFIX}/.t3-work.XXXXXX" 2>/dev/null || true)"
  if [ -z "$T3_WORK_DIR" ] || [ ! -d "$T3_WORK_DIR" ]; then
    T3_WORK_DIR=""
    echo "[entrypoint] !! could not create staging dir under ${T3_PREFIX}; keeping existing t3"
    return 0
  fi
  stage="${T3_WORK_DIR}/stage"
  backup="${T3_WORK_DIR}/backup"
  stage_pkg="${stage}/lib/node_modules/${T3_PACKAGE}"
  backup_pkg="${backup}/lib/node_modules/${T3_PACKAGE}"
  mkdir -p -- "$stage" "${backup}/bin" "$(dirname -- "$backup_pkg")" 2>/dev/null || {
    echo "[entrypoint] !! could not prepare staging dir; keeping existing t3"
    return 0
  }

  # Stage the package outside the live tree; never touch live until validated.
  # The t3 npm package has no lifecycle scripts (it downloads its runtime on
  # first launch), so the default ignore-scripts policy is respected as-is.
  if ! t3_npm_install "$spec" "$stage" "$log"; then
    if [ "$had_install" = "1" ]; then
      echo "[entrypoint] !! staging ${spec} failed - keeping existing t3${live_ver:+ ${live_ver}}"
    else
      echo "[entrypoint] !! t3 install failed - falling back to npx ${spec}"
    fi
    tail -3 "$log" 2>/dev/null | sed 's/^/[entrypoint]   /'
    return 0
  fi
  if [ ! -x "${stage}/bin/t3" ]; then
    echo "[entrypoint] !! staged t3 has no executable bin/t3 - keeping existing t3"
    return 0
  fi
  staged_ver="$(t3_read_version "$stage_pkg" 2>/dev/null || true)"
  if ! t3_version_matches "$staged_ver" "$requested"; then
    echo "[entrypoint] !! staged t3 version '${staged_ver:-unknown}' does not match requested '${requested}' - keeping existing t3"
    return 0
  fi

  # All bin entries produced by the staged package, always including t3.
  for p in "${stage}"/bin/*; do
    if [ ! -e "$p" ] && [ ! -L "$p" ]; then continue; fi
    base="$(basename -- "$p")"
    case " ${bin_names[*]} " in *" ${base} "*) ;; *) bin_names+=("$base") ;; esac
  done
  case " ${bin_names[*]} " in *" t3 "*) ;; *) bin_names+=(t3) ;; esac

  # Recovery state: backup live package and bin links outside node_modules,
  # swap staged package + bin links in, validate live, rollback on any error.
  _T3_RECOVER_PREFIX="${T3_PREFIX}"
  _T3_RECOVER_LIVE_PKG="$live_pkg"
  _T3_RECOVER_BACKUP="$backup"
  _T3_RECOVER_BACKUP_PKG="$backup_pkg"
  _T3_BIN_NAMES=("${bin_names[@]}")
  _T3_PKG_MOVED=0
  _T3_PKG_SWAP_STARTED=0
  _T3_BIN_SWAP_STARTED=0
  _T3_RECOVER_ACTIVE=1

  if [ -e "$live_pkg" ] || [ -L "$live_pkg" ]; then
    mkdir -p -- "$(dirname -- "$live_pkg")" "$(dirname -- "$backup_pkg")" 2>/dev/null || true
    if ! mv -- "$live_pkg" "$backup_pkg" 2>/dev/null; then
      echo "[entrypoint] !! could not back up existing t3 package - keeping existing t3"
      return 0
    fi
    _T3_PKG_MOVED=1
  fi
  for base in "${bin_names[@]}"; do
    p="${T3_PREFIX}/bin/${base}"
    if [ -e "$p" ] || [ -L "$p" ]; then
      if ! mv -- "$p" "${backup}/bin/${base}" 2>/dev/null; then
        echo "[entrypoint] !! could not back up existing t3 bin ${base} - keeping existing t3"
        return 0
      fi
    fi
  done

  _T3_PKG_SWAP_STARTED=1
  mkdir -p -- "$(dirname -- "$live_pkg")" "${T3_PREFIX}/bin" 2>/dev/null || true
  if ! mv -- "$stage_pkg" "$live_pkg" 2>/dev/null; then
    echo "[entrypoint] !! could not install staged t3 package - keeping existing t3"
    return 0
  fi
  _T3_BIN_SWAP_STARTED=1
  for base in "${bin_names[@]}"; do
    if [ ! -e "${stage}/bin/${base}" ] && [ ! -L "${stage}/bin/${base}" ]; then
      echo "[entrypoint] !! staged t3 bin ${base} missing - keeping existing t3"
      return 0
    fi
    if ! mv -- "${stage}/bin/${base}" "${T3_PREFIX}/bin/${base}" 2>/dev/null; then
      echo "[entrypoint] !! could not install staged t3 bin ${base} - keeping existing t3"
      return 0
    fi
  done

  if [ ! -x "${T3_PREFIX}/bin/t3" ]; then
    echo "[entrypoint] !! live t3 bin is not executable after swap - keeping existing t3"
    return 0
  fi
  new_ver="$(t3_read_version "$live_pkg" 2>/dev/null || true)"
  if ! t3_version_matches "$new_ver" "$requested"; then
    echo "[entrypoint] !! live t3 version '${new_ver:-unknown}' does not match requested '${requested}' - keeping existing t3"
    return 0
  fi

  _T3_RECOVER_ACTIVE=0
  _T3_PKG_MOVED=0
  _T3_PKG_SWAP_STARTED=0
  _T3_BIN_SWAP_STARTED=0
  hash -r 2>/dev/null || true
  if [ "$had_install" = "1" ]; then
    echo "[entrypoint] t3 updated in ${T3_PREFIX}${new_ver:+: ${new_ver}}"
  else
    echo "[entrypoint] t3 ready in ${T3_PREFIX}${new_ver:+: ${new_ver}}"
  fi
  return 0
}

ensure_t3() {
  local saved_exit saved_int saved_term
  saved_exit="$(trap -p EXIT || true)"
  saved_int="$(trap -p INT || true)"
  saved_term="$(trap -p TERM || true)"
  trap cleanup_t3_state EXIT
  trap 'cleanup_t3_state; exit 130' INT
  trap 'cleanup_t3_state; exit 143' TERM
  _ensure_t3_install || true
  if [ -n "$saved_exit" ]; then eval "$saved_exit"; else trap - EXIT; fi
  if [ -n "$saved_int" ]; then eval "$saved_int"; else trap - INT; fi
  if [ -n "$saved_term" ]; then eval "$saved_term"; else trap - TERM; fi
  cleanup_t3_state
  return 0
}

# Single resolved command used for T3 serve, pairing and fallback.
resolve_t3_cmd() {
  if [ -n "${T3_CHANNEL}" ]; then
    T3_CMD=(npx -y "${T3_PACKAGE}@${T3_CHANNEL}")
  elif [ -x "${T3_PREFIX}/bin/t3" ]; then
    T3_CMD=("${T3_PREFIX}/bin/t3")
  else
    T3_CMD=(npx -y "${T3_PACKAGE}@${T3_VERSION:-latest}")
  fi
}

# --- OpenCode: register the desktop MCP server -------------------------------
# OpenCode V2 reads local MCP servers from the global JSONC config under
# mcp.servers.<name> ({type:"local", command:[...]}). That file is user-owned
# and may hold comments, custom providers and agents, so never rewrite it:
# use OpenCode's own `mcp add` (which preserves unrelated config) and only
# when no desktop entry exists yet. An existing entry — even disabled or
# customised — is left alone.
OPENCODE_DESKTOP_MCP="${OPENCODE_DESKTOP_MCP:-/usr/local/bin/desktop-mcp}"
OPENCODE_MCP_NAME=desktop

opencode_config_scan() {  # config_dir -> configured|legacy|missing|nofile|invalid <TAB> detail
  python3 - "$1" "$OPENCODE_MCP_NAME" <<'PY'
import json
import os
import sys
from pathlib import Path

config_dir = Path(os.path.expanduser(sys.argv[1]))
name = sys.argv[2]
paths = [config_dir / "opencode.jsonc", config_dir / "opencode.json"]
existing = [path for path in paths if path.is_file()]
if not existing:
    print("nofile")
    raise SystemExit(0)


def strip_jsonc(text):
    out = []
    i = 0
    n = len(text)
    in_string = False
    escape = False
    while i < n:
        ch = text[i]
        if in_string:
            out.append(ch)
            if escape:
                escape = False
            elif ch == "\\":
                escape = True
            elif ch == '"':
                in_string = False
            i += 1
            continue
        if ch == '"':
            in_string = True
            out.append(ch)
            i += 1
            continue
        if ch == "/" and i + 1 < n and text[i + 1] == "/":
            i += 2
            while i < n and text[i] not in "\r\n":
                i += 1
            continue
        if ch == "/" and i + 1 < n and text[i + 1] == "*":
            i += 2
            while i + 1 < n and not (text[i] == "*" and text[i + 1] == "/"):
                if text[i] in "\r\n":
                    out.append(text[i])
                i += 1
            i += 2
            continue
        out.append(ch)
        i += 1
    cleaned = "".join(out)
    result = []
    in_string = False
    escape = False
    for index, ch in enumerate(cleaned):
        if in_string:
            result.append(ch)
            if escape:
                escape = False
            elif ch == "\\":
                escape = True
            elif ch == '"':
                in_string = False
            continue
        if ch == '"':
            in_string = True
            result.append(ch)
            continue
        if ch == ",":
            j = index + 1
            while j < len(cleaned) and cleaned[j] in " \t\r\n":
                j += 1
            if j < len(cleaned) and cleaned[j] in "}]":
                continue
        result.append(ch)
    return "".join(result)


valid_paths = []
first_invalid = None
for path in existing:
    try:
        cleaned = strip_jsonc(path.read_text(errors="replace").lstrip("\ufeff")).strip()
    except OSError as error:
        message = " ".join(str(error).split())
        if first_invalid is None:
            first_invalid = f"{path}: {message}"
        continue
    if not cleaned:
        # Empty or comment-only JSONC is an empty config, not an error: let
        # OpenCode's own CLI add the entry.
        continue
    try:
        data = json.loads(cleaned)
    except ValueError as error:
        message = " ".join(str(error).split())
        if first_invalid is None:
            first_invalid = f"{path}: {message}"
        continue
    if not isinstance(data, dict):
        if first_invalid is None:
            first_invalid = f"{path}: top level is not an object"
        continue
    valid_paths.append((path, data))
    mcp = data.get("mcp")
    if isinstance(mcp, dict):
        servers = mcp.get("servers")
        if isinstance(servers, dict) and name in servers:
            entry = servers[name]
            status = "configured" if isinstance(entry, dict) else "legacy"
            print(f"{status}\t{path}")
            raise SystemExit(0)
        if name in mcp:
            print(f"legacy\t{path}")
            raise SystemExit(0)
if first_invalid is not None:
    print(f"invalid\t{first_invalid}")
elif valid_paths:
    print(f"missing\t{valid_paths[0][0]}")
else:
    print("nofile")
PY
}

ensure_desktop_mcp_config() {
  if ! command -v opencode >/dev/null 2>&1; then
    echo "[entrypoint] desktop-mcp wiring skipped: opencode not installed"
    return 0
  fi
  local config_dir="${XDG_CONFIG_HOME:-$HOME/.config}/opencode"
  local scan status detail log=/tmp/opencode-mcp-add.log
  scan="$(opencode_config_scan "$config_dir" 2>/dev/null || true)"
  status="${scan%%$'\t'*}"
  detail="${scan#*$'\t'}"
  case "$status" in
    configured)
      echo "[entrypoint] desktop MCP already registered in ${detail}"
      return 0
      ;;
    legacy)
      echo "[entrypoint] desktop MCP already present (legacy key) in ${detail}; leaving config untouched"
      return 0
      ;;
    invalid)
      echo "[entrypoint] !! desktop-mcp not wired: cannot parse ${detail}; leaving config untouched"
      return 0
      ;;
    missing|nofile)
      ;;
    *)
      echo "[entrypoint] !! desktop-mcp wiring skipped: config scan failed (${scan:-no output})"
      return 0
      ;;
  esac
  if timeout --signal=TERM --kill-after=30 30 \
      opencode mcp add "$OPENCODE_MCP_NAME" --global -- "$OPENCODE_DESKTOP_MCP" >"$log" 2>&1; then
    echo "[entrypoint] wired desktop MCP into OpenCode config: $(tail -n 1 "$log")"
  else
    echo "[entrypoint] !! failed to register desktop MCP in OpenCode (see $log)"
    tail -n 3 "$log" 2>/dev/null | sed 's/^/[entrypoint]   /'
  fi
  return 0
}

# Sync install must finish (bounded) before agents/OpenCode/T3 start, so the
# first tooling render reflects the actual mise-provisioned tool set.
prep_mise_install
ensure_opencode
recover_t3_workdirs
if [ -z "${T3_CHANNEL}" ]; then
  ensure_t3
fi
resolve_t3_cmd
ensure_desktop_mcp_config

# Render the agent rules tooling block once synchronously, before T3 starts.
if command -v tooling >/dev/null 2>&1; then
  tooling update || true
fi

# --- misplaced-clone guard ----------------------------------------------------
# Projects live at $PROJECTS_DIR, which is mounted. Code cloned anywhere
# else under HOME is in the wrong place: it is not part of the projects share
# and may be lost on rebuild (only state/cache dirs are bind-mounted). Say so
# loudly.
warn_stray_repos() {
  local stray
  stray="$(find "$HOME" -maxdepth 2 -name .git -not -path "${PROJECTS_DIR}/*" 2>/dev/null | head -5)"
  [ -n "$stray" ] || return 0
  echo "[entrypoint] !! git repo(s) OUTSIDE ${PROJECTS_DIR} - keep code in the projects share:"
  printf '%s\n' "$stray" | sed 's/^/[entrypoint]      /'
}
warn_stray_repos

# --- inbound SSH (VS Code Remote-SSH, T3 SSH environments) --------------------
# T3's "Open in VS Code" builds vscode://vscode-remote/ssh-remote+<host><path>:
# no port, no path translation. It only works if <host> is SSH-reachable and
# has the same absolute paths, i.e. if this container *is* the SSH target.
#
# Key-only, root login restricted to keys. Nothing starts unless a key is
# present - an sshd nobody can authenticate to is just an open port.
#
# Host keys live in SSH_STATE_DIR (/root/.config is a bind mount) so rebuilds do
# not change the fingerprint and re-prompt every client.
start_sshd() {
  [ "${ENABLE_SSH}" = "1" ] || { echo "[entrypoint] sshd disabled (ENABLE_SSH=0)"; return 0; }
  command -v sshd >/dev/null 2>&1 || { echo "[entrypoint] sshd missing - rebuild the image"; return 0; }

  local keys_file=""
  if [ -s "${SSH_AUTHORIZED_KEYS_FILE}" ]; then
    keys_file="${SSH_AUTHORIZED_KEYS_FILE}"
  elif [ -z "${SSH_AUTHORIZED_KEYS:-}" ]; then
    echo "[entrypoint] sshd not started: no key in ${SSH_AUTHORIZED_KEYS_FILE}"
    echo "[entrypoint]   (drop an ed25519/rsa public key there to enable Remote-SSH)"
    return 0
  fi

  install -d -m 0700 "${SSH_STATE_DIR}" /root/.ssh /run/sshd
  if [ ! -f "${SSH_STATE_DIR}/host_ed25519" ]; then
    ssh-keygen -q -t ed25519 -N '' -C "codecontainer@$(hostname)" \
      -f "${SSH_STATE_DIR}/host_ed25519"
  fi

  if [ -n "$keys_file" ]; then
    install -m 0600 "${keys_file}" /root/.ssh/authorized_keys
  else
    printf '%s\n' "${SSH_AUTHORIZED_KEYS}" \
      | grep -v '^[[:space:]]*$' > /root/.ssh/authorized_keys
    chmod 0600 /root/.ssh/authorized_keys
  fi

  cat > "${SSH_STATE_DIR}/sshd_config" <<EOF
Port 22
ListenAddress 0.0.0.0
HostKey ${SSH_STATE_DIR}/host_ed25519
PidFile /run/sshd.pid
AuthorizedKeysFile /root/.ssh/authorized_keys
PermitRootLogin prohibit-password
PubkeyAuthentication yes
PasswordAuthentication no
KbdInteractiveAuthentication no
UsePAM no
UseDNS no
AllowTcpForwarding yes
AllowAgentForwarding no
X11Forwarding no
PermitTunnel no
GatewayPorts no
PrintMotd no
AcceptEnv LANG LC_*
Subsystem sftp internal-sftp
LogLevel VERBOSE
EOF

  if /usr/sbin/sshd -f "${SSH_STATE_DIR}/sshd_config" -E /tmp/sshd.log; then
    echo "[entrypoint] sshd listening on 22 (key-only, $(wc -l < /root/.ssh/authorized_keys) key(s))"
  else
    echo "[entrypoint] !! sshd failed to start - see /tmp/sshd.log"
    tail -3 /tmp/sshd.log 2>/dev/null | sed 's/^/[entrypoint]   /'
  fi
}

# VS Code installs its remote server into ~/.vscode-server; keep it on the
# persisted ~/.local bind mount so rebuilds do not re-download it.
install -d /root/.local/vscode-server
[ -e /root/.vscode-server ] || ln -s /root/.local/vscode-server /root/.vscode-server

start_sshd

# --- OpenCode HTTP API --------------------------------------------------------
# T3 Code drives the `opencode` CLI as a provider; this server is a bonus for
# `opencode --attach` and scripting. opencode defaults to a random port on
# 127.0.0.1, so both flags below are required.
OPENCODE_PID=""
if [ "$ENABLE_OPENCODE_SERVER" = "1" ] && command -v opencode >/dev/null 2>&1; then
  echo "[entrypoint] opencode serve on ${OPENCODE_HOST}:${OPENCODE_PORT}"
  opencode serve --hostname "${OPENCODE_HOST}" --port "${OPENCODE_PORT}" &
  OPENCODE_PID=$!
fi

cleanup() {
  cleanup_t3_state || true
  if [ -n "${OPENCODE_PID}" ] && kill -0 "${OPENCODE_PID}" 2>/dev/null; then
    kill "${OPENCODE_PID}" 2>/dev/null || true
  fi
  if [ -f /run/sshd.pid ]; then
    kill "$(cat /run/sshd.pid)" 2>/dev/null || true
  fi
}
trap cleanup EXIT INT TERM

banner

# --- T3 Code control surface (foreground / PID 1) ----------------------------
# One resolved T3 command (set by resolve_t3_cmd) is used for serve, pairing and
# fallbacks: T3_CHANNEL -> npx t3@<channel> (persistent install skipped above);
# otherwise persistent ~/.local/bin/t3 if present, else npx t3@T3_VERSION.
echo "[entrypoint] exec: ${T3_CMD[*]} serve --host ${T3_HOST} --port ${T3_PORT} --no-browser --base-dir ${T3CODE_HOME}"

# Runs in the background: the container comes up while T3 is ready to mint a
# token; the mise install already completed synchronously above.
print_pairing &
# Agent toolchain context: already rendered synchronously before startup. If
# the sync install failed/timed out, retry in the background and refresh the
# rules block when done; if auto-upgrade is enabled, upgrade then refresh too.
# The watcher keeps the rules block current as agents install things.
(
  if [ "${MISE_AUTO_INSTALL}" = "1" ]; then
    if [ "${MISE_SYNC_OK:-1}" != "1" ]; then
      prep_mise_retry || true
      if command -v tooling >/dev/null 2>&1; then
        tooling update || true
      fi
    fi
    if [ "${MISE_AUTO_UPGRADE}" = "1" ]; then
      prep_mise_upgrade || true
      if command -v tooling >/dev/null 2>&1; then
        tooling update || true
      fi
    fi
  fi
  if command -v tooling >/dev/null 2>&1; then
    while :; do
      tooling watch || true
      sleep 5
    done
  fi
) &

exec "${T3_CMD[@]}" serve --host "${T3_HOST}" --port "${T3_PORT}" --no-browser --base-dir "${T3CODE_HOME}"
