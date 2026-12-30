#!/bin/bash
# start-desktop.sh — bring the desktop up inside the container.
#
#   start-desktop.sh [DISPLAY]        default :0
#
# What it does, in order: probe the phone's hardware (hw-detect writes the
# environment this session needs), register the .exe handler, start the session
# bus and PulseAudio if they are not already running, set the DPI from the real
# panel size, and start xfce4-session.
#
# Under proot the X server lives outside the container (the Android host runs
# it), so DISPLAY points at the socket that was bound in.
set -euo pipefail

export DISPLAY="${1:-${DISPLAY:-:0}}"
export XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-/tmp/runtime-$USER}"
mkdir -p "$XDG_RUNTIME_DIR"
chmod 0700 "$XDG_RUNTIME_DIR"

export LANG="${LANG:-en_US.UTF-8}"
export LC_ALL="${LC_ALL:-en_US.UTF-8}"

log() { printf '\033[1m==> %s\033[0m\n' "$*"; }

# --- hardware ---------------------------------------------------------------
if command -v hw-detect >/dev/null 2>&1; then
  log "probing hardware"
  eval "$(hw-detect --export 2>/dev/null || true)"
  hw-detect --apply 2>/dev/null || true
else
  log "hw-detect not found; using defaults"
fi

# --- Windows binaries -------------------------------------------------------
if [ -x /usr/local/bin/register-binfmt.sh ]; then
  /usr/local/bin/register-binfmt.sh || true
fi

# --- session bus ------------------------------------------------------------
if [ -z "${DBUS_SESSION_BUS_ADDRESS:-}" ]; then
  if command -v dbus-launch >/dev/null 2>&1; then
    log "starting the session bus"
    eval "$(dbus-launch --sh-syntax)"
    export DBUS_SESSION_BUS_ADDRESS
  fi
fi

# --- audio ------------------------------------------------------------------
if command -v pulseaudio >/dev/null 2>&1 && ! pgrep -x pulseaudio >/dev/null 2>&1; then
  log "starting PulseAudio"
  pulseaudio --start --exit-idle-time=-1 --log-target=syslog 2>/dev/null || \
    pulseaudio --daemonize=yes --exit-idle-time=-1 2>/dev/null || true
fi

# --- display scaling --------------------------------------------------------
if [ -x /usr/local/bin/xfce-dpi-autoset ]; then
  /usr/local/bin/xfce-dpi-autoset || true
fi

# --- desktop ----------------------------------------------------------------
if command -v core-supervisor >/dev/null 2>&1; then
  log "starting the desktop under the supervisor"
  exec core-supervisor --display "$DISPLAY" -- xfce4-session
else
  log "starting xfce4-session on $DISPLAY"
  exec xfce4-session
fi
