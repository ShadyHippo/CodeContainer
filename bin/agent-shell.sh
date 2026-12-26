# shellcheck shell=bash
# agent-shell.sh - point a session's non-interactive bash shells at its screen.
#
# Adapted from pingdotgg/t3os (MIT) /usr/local/lib/t3os/agent-shell.sh.
# Codex and our container use BASH_ENV; bash runs it for non-interactive shells.
# Use only builtins, even when sourced repeatedly in a shell.
#
# Key discovery: CODECONTAINER_SESSION_KEY first, then the agent/thread ids that
# the host tools expose (OpenCode sets OPENCODE_SESSION_ID on shell tool calls,
# Claude CLAUDE_CODE_SESSION_ID, Codex CODEX_THREAD_ID, T3 T3_THREAD_ID).
# A nested agent can inherit both session ids, so CODECONTAINER_AGENT picks the
# inner one like T3OS_AGENT did.
_cc_key=''
if [[ ${CODECONTAINER_SESSION_KEY:-} =~ ^[a-zA-Z0-9_-]{1,64}$ ]]; then
  _cc_key=${CODECONTAINER_SESSION_KEY}
elif [[ ${CODECONTAINER_AGENT:-} == claude && ${CLAUDE_CODE_SESSION_ID:-} =~ ^[a-zA-Z0-9_-]{1,64}$ ]]; then
  _cc_key=${CLAUDE_CODE_SESSION_ID}
elif [[ ${CODECONTAINER_AGENT:-} == codex && ${CODEX_THREAD_ID:-} =~ ^[a-zA-Z0-9_-]{1,64}$ ]]; then
  _cc_key=${CODEX_THREAD_ID}
elif [[ ${OPENCODE_SESSION_ID:-} =~ ^[a-zA-Z0-9_-]{1,64}$ ]]; then
  _cc_key=${OPENCODE_SESSION_ID}
elif [[ ${CLAUDE_CODE_SESSION_ID:-} =~ ^[a-zA-Z0-9_-]{1,64}$ ]]; then
  _cc_key=${CLAUDE_CODE_SESSION_ID}
elif [[ ${CODEX_THREAD_ID:-} =~ ^[a-zA-Z0-9_-]{1,64}$ ]]; then
  _cc_key=${CODEX_THREAD_ID}
elif [[ ${T3_THREAD_ID:-} =~ ^[a-zA-Z0-9_-]{1,64}$ ]]; then
  _cc_key=${T3_THREAD_ID}
fi

# Explicit override (shared desktop, SSH forwarding, xvfb-run, tests) wins.
# Drop a stale private-screen XAUTHORITY pointing inside the screens state dir,
# but preserve an explicit external XAUTHORITY (e.g. SSH or shared desktop).
if [[ -n ${CODECONTAINER_DISPLAY:-} ]]; then
  export DISPLAY="$CODECONTAINER_DISPLAY"
  _cc_dir=${CODECONTAINER_SCREENS_DIR:-/tmp/codecontainer-screens}
  _cc_dir=${_cc_dir%/}
  if [[ -n ${XAUTHORITY:-} && ${XAUTHORITY} == "$_cc_dir/"* ]]; then
    unset XAUTHORITY
  fi
else
  # Clear a DISPLAY/XAUTHORITY inherited from an outer session's guarded screen.
  # Keep other explicit displays (SSH forwarding, xvfb-run, the shared desktop).
  if [[ -n ${CODECONTAINER_SCREEN:-} && ${DISPLAY:-} == "${CODECONTAINER_SCREEN#* }" &&
    ${CODECONTAINER_SCREEN%% *} != "$_cc_key" ]]; then
    unset DISPLAY XAUTHORITY
  fi
  _cc_dir=${CODECONTAINER_SCREENS_DIR:-/tmp/codecontainer-screens}
  # Every account can write to /tmp. Trust a screen only in this user's own
  # folder (owned by our uid, not a symlink), with a real X socket behind it.
  if [[ -n $_cc_key && -z ${DISPLAY:-} && -O $_cc_dir && ! -L $_cc_dir && -d $_cc_dir &&
    -r "$_cc_dir/by-key/$_cc_key" && ! -L "$_cc_dir/by-key/$_cc_key" ]] &&
    read -r _cc_display <"$_cc_dir/by-key/$_cc_key" &&
    [[ ${CODECONTAINER_SCREEN:-} != "$_cc_key $_cc_display" ]] && # removed on purpose, e.g. env -u DISPLAY
    [[ $_cc_display =~ ^:1[0-9][0-9]$ && -S /tmp/.X11-unix/X${_cc_display#:} ]]; then
    export DISPLAY="$_cc_display" CODECONTAINER_SCREEN="$_cc_key $_cc_display"
    unset XAUTHORITY
    _cc_num=$(( ${_cc_display#:} - 100 ))
    _cc_xauth="$_cc_dir/spaces/$_cc_num/Xauthority"
    if [[ -r $_cc_xauth && ! -L $_cc_xauth ]]; then
      export XAUTHORITY="$_cc_xauth"
    fi
  fi
fi
unset _cc_key _cc_dir _cc_display _cc_num _cc_xauth
