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

# Who this session is, before anything asks.
#
# The app starts this script as a normal user with env -i, so HOME, USER and
# LOGNAME may be absent or may point at a home this user cannot write. hw-detect
# writes per-user configuration and every XDG lookup reads these, so they are
# settled here, from the passwd entry for this uid, rather than assumed.
if [ -z "${HOME:-}" ] || [ ! -w "${HOME:-/nonexistent}" ]; then
  home_from_passwd="$(getent passwd "$(id -u)" 2>/dev/null | cut -d: -f6 || true)"
  if [ -n "$home_from_passwd" ] && [ -d "$home_from_passwd" ] && [ -w "$home_from_passwd" ]; then
    HOME="$home_from_passwd"
  else
    HOME="/tmp/home-$(id -u)"
    mkdir -p "$HOME" 2>/dev/null || true
  fi
  export HOME
fi
USER="$(id -un 2>/dev/null || echo "${USER:-user}")"; export USER
LOGNAME="${LOGNAME:-$USER}"; export LOGNAME

export XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-/tmp/runtime-$USER}"
mkdir -p "$XDG_RUNTIME_DIR"
chmod 0700 "$XDG_RUNTIME_DIR"

export LANG="${LANG:-en_US.UTF-8}"
export LC_ALL="${LC_ALL:-en_US.UTF-8}"

log() { printf '\033[1m==> %s\033[0m\n' "$*"; }

# Say who we are, so a prompt reads like a device rather than a build machine.
if [ -r /etc/hostname ]; then
  wanted="$(head -1 /etc/hostname)"
  if [ -n "$wanted" ] && [ "$(hostname 2>/dev/null)" != "$wanted" ]; then
    hostname "$wanted" 2>/dev/null || true
  fi
fi

# --- hardware ---------------------------------------------------------------
# hw-detect runs after HOME, USER and LOGNAME are set above, and its own words
# are kept: a probe whose failure is thrown away is a probe nobody can debug
# from the device. Quiet means one line, not silence.
if command -v hw-detect >/dev/null 2>&1; then
  log "probing hardware as $USER (home $HOME)"
  if export_out="$(hw-detect --export 2>&1)"; then
    eval "$export_out" || log "hw-detect --export printed something that would not evaluate"
  else
    log "hw-detect --export failed: $(printf '%s' "$export_out" | tail -1)"
  fi
  if apply_out="$(hw-detect --apply 2>&1)"; then
    printf '%s\n' "$apply_out" | while IFS= read -r line; do
      [ -n "$line" ] && log "$line"
    done
  else
    log "hw-detect --apply failed: $(printf '%s' "$apply_out" | tail -1)"
  fi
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
  # A user-mode daemon is the one that works here: PulseAudio 17 only warns
  # about running as root, and its socket module binds inside the runtime
  # directory. System mode looked tidier but its socket module refuses to
  # initialise in this image, which is what left every program with a
  # connection refused.
  log "starting PulseAudio"
  export XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-/run/exe2arm}"
  mkdir -p "$XDG_RUNTIME_DIR" 2>/dev/null || true
  chmod 700 "$XDG_RUNTIME_DIR" 2>/dev/null || true
  pulseaudio --log-target=stderr --exit-idle-time=-1 --disallow-exit \
    >/tmp/pulse-start.log 2>&1 &
  PULSE_PID=$!
  for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do
    [ -S "$XDG_RUNTIME_DIR/pulse/native" ] && break
    sleep 0.5
  done
  if kill -0 "$PULSE_PID" 2>/dev/null && [ -S "$XDG_RUNTIME_DIR/pulse/native" ]; then
    export PULSE_SERVER="unix:$XDG_RUNTIME_DIR/pulse/native"
    log "PulseAudio is up on $PULSE_SERVER"
  else
    log "PulseAudio did not come up: $(tail -3 /tmp/pulse-start.log 2>/dev/null | tr '\n' ' ')"
    # System mode is the fallback rather than the first choice.
    mkdir -p /run/pulse 2>/dev/null || true
    chown pulse:pulse /run/pulse 2>/dev/null || true
    pulseaudio --system --disallow-exit --log-target=stderr >/tmp/pulse-system.log 2>&1 &
    sleep 2
    if [ -S /run/pulse/native ]; then
      export PULSE_SERVER="unix:/run/pulse/native"
      log "a system-mode PulseAudio is up instead"
    else
      log "no sound server started: $(tail -3 /tmp/pulse-system.log 2>/dev/null | tr '\n' ' ')"
    fi
  fi
fi
export PULSE_SERVER="${PULSE_SERVER:-unix:${XDG_RUNTIME_DIR:-/run/exe2arm}/pulse/native}"

# --- display scaling --------------------------------------------------------
if [ -x /usr/local/bin/xfce-dpi-autoset ]; then
  /usr/local/bin/xfce-dpi-autoset || true
fi

# --- proot ------------------------------------------------------------------
# Under proot every process is traced, and user namespaces are usually blocked,
# so Firefox's sandbox cannot work and it exits before drawing a window. Turn
# the sandbox off only in that case, and say so, rather than weakening it
# everywhere.
if [ -r /proc/self/status ]; then
  tracer_pid=$(awk '/^TracerPid:/{print $2}' /proc/self/status 2>/dev/null)
  if [ -n "${tracer_pid:-}" ] && [ "$tracer_pid" != "0" ]; then
    export MOZ_DISABLE_CONTENT_SANDBOX=1
    export MOZ_DISABLE_GMP_SANDBOX=1
    log "running under ptrace (proot): Firefox's sandbox is disabled so it can start"
  fi
fi

# --- graphics ---------------------------------------------------------------
# Record which GPU this device actually has before anything tries to draw.
# gpu-setup never blocks the desktop: it reports, and says software when there
# is no usable GPU.
if command -v audio-setup >/dev/null 2>&1; then
  audio-setup 2>&1 | while IFS= read -r line; do log "$line"; done
fi

if command -v gpu-setup >/dev/null 2>&1; then
  gpu-setup 2>&1 | while IFS= read -r line; do log "$line"; done
fi

# --- desktop ----------------------------------------------------------------
# The pieces are started here, in order, instead of leaving it to
# xfce4-session's session definition. A session that decides it is in failsafe
# mode starts the window manager and nothing else, which looks exactly like a
# broken desktop: a bare screen with no panel and no icons. Starting the four
# components explicitly is deterministic, and each one is only started if it is
# not already running.
start_component() {
  name="$1"; shift
  if pgrep -x "$name" >/dev/null 2>&1; then
    log "$name is already running"
    return 0
  fi
  if ! command -v "$name" >/dev/null 2>&1; then
    log "$name is not installed; skipping"
    return 1
  fi
  log "starting $name"
  "$@" >/dev/null 2>&1 &
  return 0
}

start_component xfsettingsd xfsettingsd
start_component xfwm4 xfwm4
# Give the window manager a moment to take the selection before the panel asks
# it for the work area; without it the panel can size itself to nothing.
for _ in 1 2 3 4 5 6 7 8 9 10; do
  pgrep -x xfwm4 >/dev/null 2>&1 && break
  sleep 0.5
done
start_component xfce4-panel xfce4-panel
# xfdesktop draws a full-screen window over the root and paints it itself. In
# this image it cannot load the backdrop (its image loader falls back when its
# sandbox is unavailable), so it covers the root with an empty window and the
# wallpaper never appears, no matter who paints the root underneath. The theme
# turns desktop icons off, so it is not started at all; the wallpaper is painted
# on the root window by exe2arm-wallpaper.
if [ "${EXE2ARM_DESKTOP_ICONS:-0}" = "1" ]; then
  start_component xfdesktop xfdesktop
else
  log "desktop icons are off, so xfdesktop is not started; the wallpaper is painted on the root window"
fi

if ! pgrep -x xfwm4 >/dev/null 2>&1; then
  log "no window manager; falling back to xfce4-session"
  if command -v core-supervisor >/dev/null 2>&1; then
    exec core-supervisor --display "$DISPLAY" -- xfce4-session
  fi
  exec xfce4-session
fi

# xfdesktop names its backdrops after the monitors it finds, which is not the
# name the config guessed, so put the picture on whatever it actually has.
if [ -x /usr/local/bin/exe2arm-wallpaper ]; then
  /usr/local/bin/exe2arm-wallpaper 2>&1 | while IFS= read -r line; do log "$line"; done
fi

log "desktop is up on $DISPLAY"
# Stay in the foreground for as long as the window manager lives, so whoever
# started this script has something to wait on and to stop.
while pgrep -x xfwm4 >/dev/null 2>&1; do
  sleep 5
done
log "the window manager exited; stopping"

