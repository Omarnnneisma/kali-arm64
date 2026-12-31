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

echo "wallpaper set on $SET_COUNT screen(s): $IMAGE"
