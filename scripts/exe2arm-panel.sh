#!/bin/sh
# Show, hide or toggle the guest's panel.
#
# The panel hides itself by default because the app around it already has a
# dock, and two bars on a phone-sized screen is one too many. This is the way
# back: it is a default, not a law.
#
#   exe2arm-panel toggle|show|hide

set -u

command -v xfconf-query >/dev/null 2>&1 || { echo "xfconf-query is missing" >&2; exit 1; }

ACTION="${1:-toggle}"

panels() {
  xfconf-query -c xfce4-panel -l 2>/dev/null | grep -E '^/panels/panel-[0-9]+/autohide$'
}

current() {
  xfconf-query -c xfce4-panel -p "$1" 2>/dev/null || echo 0
}

set_all() {
  value="$1"
  changed=0
  for prop in $(panels); do
    xfconf-query -c xfce4-panel -p "$prop" -s "$value" 2>/dev/null && changed=$((changed + 1))
  done
  if [ "$changed" = "0" ]; then
    # No panel has an autohide property yet: create it on panel-1.
    xfconf-query -c xfce4-panel -p /panels/panel-1/autohide -n -t uint -s "$value" 2>/dev/null || true
  fi
}

case "$ACTION" in
  show) set_all 0; echo "panel shown" ;;
  hide) set_all 2; echo "panel hidden until the edge is touched" ;;
  toggle)
    FIRST="$(panels | head -1)"
    if [ -n "$FIRST" ] && [ "$(current "$FIRST")" != "0" ]; then
      set_all 0; echo "panel shown"
    else
      set_all 2; echo "panel hidden until the edge is touched"
    fi ;;
  *) echo "usage: exe2arm-panel toggle|show|hide" >&2; exit 2 ;;
esac

# The panel reads its autohide setting at start.
if pgrep -x xfce4-panel >/dev/null 2>&1; then
  xfce4-panel --restart >/dev/null 2>&1 || true
fi
