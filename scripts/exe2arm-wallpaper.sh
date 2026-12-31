#!/bin/sh
# Put the wallpaper on every screen the session actually has.
#
# xfdesktop keeps its backdrop per screen, per monitor and per workspace, and it
# only paints the ones whose names it recognises. A config that names monitor0
# does nothing on a screen called something else, and the failure is silent: the
# desktop just shows the fallback colour. So ask xfdesktop what it has, and set
# the picture on each of those, then add a default for anything new.
#
#   exe2arm-wallpaper [image]

set -u

IMAGE="${1:-}"
THEME_DIR=/usr/local/share/exe2arm/themes

if [ -z "$IMAGE" ]; then
  DIRECTION="$(cat "$THEME_DIR/current" 2>/dev/null || echo calm)"
  IMAGE="/usr/share/backgrounds/exe2arm-$DIRECTION.png"
fi
# A portrait picture cropped into a landscape screen shows a slice of the mark
# and nothing else, so pick the drawing that matches the screen.
if command -v xdpyinfo >/dev/null 2>&1 && [ -n "${DISPLAY:-}" ]; then
  DIMS="$(xdpyinfo 2>/dev/null | awk '/dimensions:/{print $2; exit}')"
  W="${DIMS%x*}"; H="${DIMS#*x}"
  if [ -n "$W" ] && [ -n "$H" ] && [ "$W" -gt "$H" ] 2>/dev/null; then
    WIDE="${IMAGE%.png}-wide.png"
    [ -f "$WIDE" ] && IMAGE="$WIDE"
  fi
fi
[ -f "$IMAGE" ] || IMAGE=/usr/share/backgrounds/exe2arm-dark.png
[ -f "$IMAGE" ] || exit 0

command -v xfconf-query >/dev/null 2>&1 || exit 0

set_prop() {
  xfconf-query -c xfce4-desktop -p "$1" -s "$2" 2>/dev/null || true
}

CHANNEL_LIST="$(xfconf-query -c xfce4-desktop -l 2>/dev/null || true)"
SET_COUNT=0
for prop in $(printf '%s\n' "$CHANNEL_LIST" | grep -E '/backdrop/screen[0-9]+/monitor[^/]+/workspace[0-9]+/last-image$'); do
  set_prop "$prop" "$IMAGE"
  SET_COUNT=$((SET_COUNT + 1))
done

# Nothing existed yet: create the usual shape so a fresh session is not blank.
if [ "$SET_COUNT" = "0" ]; then
  for ws in 0; do
    xfconf-query -c xfce4-desktop -p "/backdrop/screen0/monitor0/workspace$ws/last-image" \
      -n -t string -s "$IMAGE" 2>/dev/null || true
    xfconf-query -c xfce4-desktop -p "/backdrop/screen0/monitor0/workspace$ws/image-style" \
      -n -t int -s 5 2>/dev/null || true
    SET_COUNT=$((SET_COUNT + 1))
  done
fi

# Fill mode, so the picture is cropped rather than tiled or stretched.
for prop in $(printf '%s\n' "$CHANNEL_LIST" | grep -E '/backdrop/screen[0-9]+/monitor[^/]+/workspace[0-9]+/image-style$'); do
  set_prop "$prop" 5
done

# xfdesktop reads the property, but in this image it can hold the desktop
# manager selection and still paint nothing (its image loader falls back when
# its sandbox is unavailable). Painting the root window directly is the
# guarantee, and it is what a user sees either way.
PAINTED="no"
if command -v feh >/dev/null 2>&1 && [ -n "${DISPLAY:-}" ]; then
  if feh --no-fehbg --bg-fill "$IMAGE" >/dev/null 2>&1; then
    PAINTED="feh"
  fi
fi

if [ "$PAINTED" = "no" ] && command -v xfdesktop >/dev/null 2>&1 && pgrep -x xfdesktop >/dev/null 2>&1; then
  xfdesktop --reload >/dev/null 2>&1 || true
  PAINTED="xfdesktop-reload"
fi

echo "wallpaper set on $SET_COUNT screen(s), painted by $PAINTED: $IMAGE"
